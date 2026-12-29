import HejoCore
import SwiftUI

/// 답 하나를 흐르듯 나타내는 데 필요한 것. 목록이 만들어 말풍선 본문에 넘긴다.
@MainActor struct AnswerRevealContext {
    let id: String
    let phase: AnswerRevealPhase
    let tracker: AnswerRevealTracker
    let sourceLength: Int
    /// 글이 다 나타나고 다 선명해졌을 때 한 번 부른다.
    var onFinished: (@MainActor () -> Void)?
}

/// 파싱한 답. 전체 번호는 조각 순서대로 이어 세고, 칩은 1글자다.
struct AnswerRevealParts {
    enum Part {
        case markdown([MarkdownBlock], count: Int)
        case chip(ArtifactChipModel)
    }

    /// 한 장면에 그릴 조각.
    enum Visible {
        case markdown([RevealedBlock])
        case chip(ArtifactChipModel, alpha: Double)
    }

    var parts: [Part] = []
    var total = 0
    /// 너무 길어 효과 없이 모두 보인다.
    var isImmediate = false

    init() {}

    init(source: String, isStreaming: Bool, artifacts: [MessageArtifact]?, earlier: ArraySlice<String> = []) {
        let report = artifacts.map { ArtifactFence.pieces(source, artifacts: $0, streaming: isStreaming) } ?? [.markdown(source)]
        let pieces = earlier.isEmpty ? report : earlier.map(ArtifactChatPiece.markdown) + report
        let isLong = ArtifactFence.isLong(pieces)
        isImmediate = isLong || earlier.reduce(source.count) { $0 + $1.count } >= MarkdownParser.plainTextLimit
        for (index, piece) in pieces.enumerated() {
            switch piece {
            case .markdown(let text):
                let blocks = isLong ? [.plain(text)] : MarkdownParser.parse(text, streaming: isStreaming && index >= earlier.count)
                let count = MarkdownReveal.count(blocks)
                parts.append(.markdown(blocks, count: count))
                total += count
            case .chip(let chip):
                parts.append(.chip(chip))
                total += 1
            }
        }
    }

    /// 보이는 조각만. 첫 글자 전에는 첫 글자를 투명하게 두어 말풍선이 처음부터 한 줄 높이를 갖는다.
    func visible(in frame: RevealFrame) -> [Visible] {
        // 기호만 와서 아직 보일 글자가 없다.
        if total == 0 { return [.markdown([RevealedBlock(block: .plain(" "))])] }
        let frame = frame.shown == 0 ? RevealFrame(shown: 1, solid: 0, alphas: [0]) : frame
        var offset = 0
        var result: [Visible] = []
        for part in parts {
            switch part {
            case .markdown(let blocks, let count):
                let slice = frame.slice(offset: offset, count: count)
                guard slice.shown > 0 else { return result }
                result.append(.markdown(MarkdownReveal.visible(blocks, frame: slice)))
                offset += count
            case .chip(let chip):
                let slice = frame.slice(offset: offset, count: 1)
                guard slice.shown > 0 else { return result }
                result.append(.chip(chip, alpha: slice.alpha(at: 0)))
                offset += 1
            }
        }
        return result
    }
}

/// 말풍선 본문이 `@Local`로 갖는, 관찰하지 않는 상자. (본문, 진행 여부, 결과물)이 같으면 파싱 결과를 다시 쓴다.
@MainActor final class AnswerRevealCache {
    private var key: (texts: [String], isStreaming: Bool, artifacts: [MessageArtifact])?
    private var parts = AnswerRevealParts()
    private var isActive = false

    /// 나타내는 답인가. 한 번 참이면 끝난 뒤에도 참이라 같은 뷰가 남고 배치와 글자 선택이 튀지 않는다.
    /// 주제를 연 뒤 이어 받는 답은 첫 장면을 그려야 추적 상자가 알게 되므로 진행 중이면 늘 참이다.
    func isActive(for reveal: AnswerRevealContext) -> Bool {
        if !isActive { isActive = reveal.phase == .streaming || reveal.tracker.isRevealing(reveal.id) }
        return isActive
    }

    func parts(texts: [String], isStreaming: Bool, artifacts: [MessageArtifact]) -> AnswerRevealParts {
        if let key, key.isStreaming == isStreaming, key.artifacts == artifacts, key.texts == texts { return parts }
        key = (texts, isStreaming, artifacts)
        parts = AnswerRevealParts(source: texts.last ?? "", isStreaming: isStreaming, artifacts: artifacts, earlier: texts.dropLast())
        return parts
    }
}

/// 여러 말풍선도 답 하나의 시계로 그린다. 아직 첫 글자가 안 나온 말풍선은 자리도 잡지 않는다.
struct AnswerBubbles<Content: View>: View {
    let texts: [String]
    let isStreaming: Bool
    let artifacts: [MessageArtifact]
    let reveal: AnswerRevealContext?
    @ViewBuilder let content: (_ visible: [AnswerRevealParts.Visible]?, _ first: Bool, _ last: Bool) -> Content
    @Local private var cache = AnswerRevealCache()

    var body: some View {
        if texts.count == 1 {
            content(nil, true, true)
        } else if let reveal, cache.isActive(for: reveal) {
            let parts = cache.parts(texts: texts, isStreaming: isStreaming, artifacts: artifacts)
            AnswerRevealText(reveal: reveal, parts: parts) { visible in
                bubbles(visible)
            }
        } else {
            let parts = cache.parts(texts: texts, isStreaming: isStreaming, artifacts: artifacts)
            bubbles(parts.visible(in: .all))
        }
    }

    /// 앞말마다 마크다운 조각 하나, 그 뒤의 글과 결과물은 모두 마지막 보고다.
    private func bubbles(_ visible: [AnswerRevealParts.Visible]) -> some View {
        let last = texts.count - 1
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(0..<min(visible.count, texts.count), id: \.self) { index in
                let pieces = index == last ? Array(visible[index...]) : [visible[index]]
                content(pieces, index == 0, index == last)
            }
        }
    }
}

/// 답을 장면마다 나타난 데까지 그린다. 시계가 이 안에만 있어 장면마다 행과 목록을 다시 그리지 않는다.
struct AnswerRevealText<Content: View>: View {
    let reveal: AnswerRevealContext
    let parts: AnswerRevealParts
    @ViewBuilder let content: ([AnswerRevealParts.Visible]) -> Content
    /// 보일 것도 선명해질 것도 없어 시계를 멈췄다.
    @Local private var isPaused = false
    @Local private var didFinish = false
    @Local private var identity = AnswerRevealProbe.Body()
    @EffectiveReduceMotion private var reduceMotion
    @Environment(\.answerRevealProbe) private var probe

    var body: some View {
        TimelineView(.animation(paused: isPaused)) { _ in
            let scene = nextScene()
            // 멈춰 있어도 본문이 바뀌면 부모가 다시 그려 이 장면을 새로 계산하고, 그때 시계가 다시 돈다.
            content(scene.visible)
                .onChange(of: scene.isIdle, initial: true) { _, isIdle in isPaused = isIdle }
                .onChange(of: scene.isIdle && reveal.phase != .streaming, initial: true) { _, isFinished in
                    guard isFinished, !didFinish else { return }
                    didFinish = true
                    reveal.onFinished?()
                }
        }
    }

    /// 시각은 단조 시계로 잰다. 멈췄던 `TimelineView`의 `context.date`는 오래된 값일 수 있다.
    private func nextScene() -> (visible: [AnswerRevealParts.Visible], isIdle: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        let frame = reveal.tracker.frame(
            reveal.id, total: parts.total, phase: reveal.phase, reduceMotion: reduceMotion || parts.isImmediate, now: now, sourceLength: reveal.sourceLength)
        let visible = parts.visible(in: frame)
        probe?.record(
            id: reveal.id, body: identity, shown: min(frame.shown, parts.total), total: parts.total, solid: min(frame.solid, parts.total),
            cost: ProcessInfo.processInfo.systemUptime - now)
        return (visible, frame.solid >= parts.total)
    }
}

/// 장면마다 무엇을 그렸는지 적는 상자(시험용, 기본은 없음). 화면 동작에는 영향이 없다.
@MainActor final class AnswerRevealProbe {
    struct Record {
        let id: String
        let body: Body
        let shown: Int
        let total: Int
        let solid: Int
        /// 장면 계산에 든 시간(초, 파싱 제외).
        let cost: Double
        let time: ContinuousClock.Instant
    }

    /// 뷰가 새로 만들어졌는지 가리는 표.
    final class Body: Equatable, Sendable {
        static func == (lhs: Body, rhs: Body) -> Bool { lhs === rhs }
    }

    private(set) var records: [Record] = []

    func record(id: String, body: Body, shown: Int, total: Int, solid: Int, cost: Double) {
        records.append(Record(id: id, body: body, shown: shown, total: total, solid: solid, cost: cost, time: .now))
    }
}

private struct AnswerRevealProbeKey: EnvironmentKey {
    static let defaultValue: AnswerRevealProbe? = nil
}

extension EnvironmentValues {
    var answerRevealProbe: AnswerRevealProbe? {
        get { self[AnswerRevealProbeKey.self] }
        set { self[AnswerRevealProbeKey.self] = newValue }
    }
}
