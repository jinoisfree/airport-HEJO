import HejoCore
import SwiftUI

struct AnswerRatingView: View {
    let message: Message
    let model: TerminalModel
    let rating: AnswerRatingModel
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AnswerRating.allCases, id: \.self) { choice in
                let selected = message.rating == choice
                let icon = Self.icon(choice, selected: selected)
                Button {
                    Task { await rating.toggle(choice, for: message, in: model) }
                } label: {
                    Image(systemName: icon.symbol)
                        .font(.system(size: 12))
                        .frame(width: 22, height: 22)
                        .foregroundStyle(selected ? palette.ticketNumber : palette.cardSubtle)
                }
                .buttonStyle(.hejo)
                .accessibilityLabel(icon.label)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("message.rating.\(choice.rawValue)")
                .help(icon.help)
            }
        }
        .disabled(rating.saving)
    }

    static func icon(_ choice: AnswerRating, selected: Bool) -> (symbol: String, label: String, help: String) {
        let symbol = switch choice {
        case .good: "hand.thumbsup"
        case .neutral: "minus.circle"
        case .bad: "hand.thumbsdown"
        }
        let title = title(choice)
        return (selected ? symbol + ".fill" : symbol, "답 평가 \(title)", selected ? "\(title) 평가 취소" : title)
    }

    static func title(_ choice: AnswerRating) -> String {
        switch choice {
        case .good: "좋았다"
        case .neutral: "보통이다"
        case .bad: "별로다"
        }
    }
}
