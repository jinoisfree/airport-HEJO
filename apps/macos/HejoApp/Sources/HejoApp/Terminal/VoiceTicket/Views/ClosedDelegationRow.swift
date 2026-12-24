import HejoCore
import SwiftUI

/// 보고까지 끝났거나 상태를 모르는 위임의 접힌 한 줄(높이 26).
struct ClosedDelegationRow: View {
    let link: DelegationLink
    let displayName: String
    let open: () -> Void
    @Environment(\.palette) private var palette

    static let height: CGFloat = 26

    var body: some View {
        let target = DelegationLinksView.target(of: link, name: displayName, ink: palette.cardInk)
        let report = Text("자세히 보기").fontWeight(.semibold).foregroundStyle(palette.isDark ? palette.accent : palette.ticketNumber)
        Button(action: open) {
            HStack(spacing: 8) {
                AvatarView(profile: link.profile, name: displayName, size: 20)
                (link.isReport ? Text("\(report) · \(target)") : target).lineLimit(1)
                Text("›")
            }
            .font(.system(size: 12))
            .foregroundStyle(palette.cardSubtle)
            .padding(.leading, 3).padding(.trailing, 10)
            .frame(height: Self.height)
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(palette.agentBubbleBorder, lineWidth: 1))
        }
        .buttonStyle(.hejo)
        .accessibilityLabel(DelegationLinksView.label(for: link, displayName: displayName))
        .accessibilityIdentifier(DelegationLinksView.accessibilityID)
        .frame(maxWidth: VoiceTicketCard.maximumWidth, alignment: .leading)
    }
}
