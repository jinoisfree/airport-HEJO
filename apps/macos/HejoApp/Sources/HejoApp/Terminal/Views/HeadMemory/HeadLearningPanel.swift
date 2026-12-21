import HejoCore
import SwiftUI

/// 각 영역을 따로 읽어 느린 스킬 조회가 평가와 활용 표시를 막지 않게 한다.
enum HeadLearningState<Value: Sendable & Equatable>: Equatable {
    case loading, loaded(Value), failed(String)

    @MainActor
    static func fetch(_ read: () async throws -> Value) async -> Self {
        do { return .loaded(try await read()) }
        catch { return .failed(HeadMemoryModel.message(for: error)) }
    }
}

struct HeadLearningPanel: View {
    let service: any HeadMemoryService
    let unassigned: Bool
    let members: [Member]
    @Environment(\.palette) private var palette
    @Local private var revision = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("기억 활용").font(.headline)
                    Spacer()
                    Button { revision += 1 } label: {
                        HeadMemoryButtonLabel(title: "새로고침", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.hejo)
                }
                if unassigned {
                    Text("헤드를 지정하면 기억 활용과 익힌 요령을 볼 수 있어요.")
                } else {
                    LearningSection(read: service.headUsage) { usage in
                        ViewThatFits(in: .horizontal) {
                            HStack { usageChips(usage) }
                            VStack(alignment: .leading) { usageChips(usage) }
                        }
                    }
                }
                Divider()
                Text("답 평가 · 최근 90일").font(.headline)
                Text("항목별로 평가가 10건 이상이면 평균 점수를 보여 드려요.").foregroundStyle(palette.dim)
                LearningSection(read: service.ratingSummary) { summary in
                    ratings(summary)
                }
                if !unassigned {
                    Divider()
                    Text("익힌 요령 · 전체 스킬").font(.headline)
                    Text("기본 스킬도 포함해요. 새 표시는 이번 플러그인 실행 중 헤드가 만들거나 바꾼 요령이에요.")
                        .foregroundStyle(palette.dim)
                    LearningSection(read: service.headSkills) { skills in
                        skillList(skills)
                    }
                }
            }
            .id(revision)
            .font(.system(size: 13))
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("headMemory.learning")
    }

    @ViewBuilder func usageChips(_ usage: HeadUsage) -> some View {
        HeadMemoryStatChip(label: "최근 30일 사용", value: "\(usage.recent)건")
        HeadMemoryStatChip(label: "한 번도 안 쓰임", value: "\(usage.unused)건")
        HeadMemoryStatChip(label: "보관", value: "\(usage.archived)건")
    }

    static func ratingText(count: Int, score: Double?) -> String {
        guard let score else { return "\(count)건" }
        return "\(count)건 · \(score.formatted(.number.precision(.fractionLength(0...1))))점"
    }

    private func rating(_ label: String, _ value: RatingAggregate) -> some View {
        LabeledContent(label, value: Self.ratingText(count: value.count, score: value.score))
            .monospacedDigit()
    }

    @ViewBuilder func ratings(_ summary: RatingSummary) -> some View {
        rating("전체", summary.overall)
        rating("헤드 · 기억 포함", summary.headWithMemory)
        rating("헤드 · 기억 없음", summary.headWithoutMemory)
        Text("직원별").bold()
        if summary.employees.isEmpty {
            Text("아직 평가한 답이 없어요.").foregroundStyle(palette.dim)
        }
        ForEach(summary.employees, id: \.profile) { employee in
            LabeledContent(StaffNames.displayName(of: employee.profile, among: members),
                           value: Self.ratingText(count: employee.count, score: employee.score))
                .monospacedDigit()
        }
        Text("‘별로다’를 받은 답에 쓰인 기억").bold()
        if summary.badMemories.isEmpty {
            Text("검토할 기억이 없어요.").foregroundStyle(palette.dim)
        }
        ForEach(summary.badMemories) { memory in
            Text(verbatim: memory.line).textSelection(.enabled)
        }
    }

    @ViewBuilder func skillList(_ skills: [HeadSkill]) -> some View {
        if skills.isEmpty {
            Text("표시할 스킬이 없어요.").foregroundStyle(palette.dim)
        }
        LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(skills.indices, id: \.self) { index in
                let skill = skills[index]
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(verbatim: skill.name).bold()
                        if skill.isNew {
                            Text("새 요령").font(.caption.bold()).foregroundStyle(palette.accent)
                        }
                    }
                    if !skill.description.isEmpty {
                        Text(verbatim: skill.description).foregroundStyle(palette.dim)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct LearningSection<Value: Sendable & Equatable, Content: View>: View {
    let read: () async throws -> Value
    @ViewBuilder let content: (Value) -> Content
    @Local private var state: HeadLearningState<Value> = .loading

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch state {
            case .loading: ProgressView("불러오는 중").controlSize(.small)
            case .failed(let message): Text(message).foregroundStyle(TerminalPalette.error)
            case .loaded(let value): content(value)
            }
        }
        .task {
            let result = await HeadLearningState.fetch(read)
            if !Task.isCancelled { state = result }
        }
        .onDisappear { state = .loading }
    }
}
