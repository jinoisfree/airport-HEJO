import HejoCore
import SwiftUI

struct AnswerRatingView: View {
    let message: Message
    let model: TerminalModel
    @Local private var rating = AnswerRatingModel()
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                ForEach(AnswerRating.allCases, id: \.self) { choice in
                    let selected = message.rating == choice
                    let title = Self.title(choice)
                    Button {
                        Task { await rating.toggle(choice, for: message, in: model) }
                    } label: {
                        Text(title).font(.system(size: 11, weight: selected ? .bold : .regular))
                            .padding(.horizontal, 7).frame(height: 22)
                            .foregroundStyle(selected ? TerminalPalette.amberInk : palette.cardInk)
                            .background(selected ? palette.accent : palette.cardBackground, in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.cardInk.opacity(0.16), lineWidth: 1))
                    }
                    .buttonStyle(.hejo)
                    .accessibilityLabel("답 평가 \(title)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("message.rating.\(choice.rawValue)")
                    .help(selected ? "평가 취소" : title)
                }
            }
            .disabled(rating.saving)
            if rating.failed {
                Text("평가를 저장하지 못했어요.").font(.system(size: 11)).foregroundStyle(TerminalPalette.error)
            }
        }
    }

    static func title(_ choice: AnswerRating) -> String {
        switch choice {
        case .good: "좋았다"
        case .neutral: "보통이다"
        case .bad: "별로다"
        }
    }
}
