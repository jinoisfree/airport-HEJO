import HejoCore
import SwiftUI

/// 보고까지 끝났거나 상태를 모르는 위임의 접힌 한 줄(높이 26).
struct ClosedDelegationRow: View {
    let link: DelegationLink
    let displayName: String
    let open: () -> Void

    static let height: CGFloat = 26

    var body: some View {
        Button(action: open) {
            Text(DelegationLinksView.label(for: link, displayName: displayName)).font(.system(size: 12)).lineLimit(1)
                .frame(height: Self.height)
        }
        .buttonStyle(.hejo)
    }
}
