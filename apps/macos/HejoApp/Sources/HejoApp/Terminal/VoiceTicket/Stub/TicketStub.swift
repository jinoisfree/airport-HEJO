import SwiftUI

/// 탑승권의 오른쪽 조각(`width`×40). 누르기와 접근성은 카드가 맡는다.
struct TicketStub: View {
    let phase: TicketPhase
    let flightCode: String
    let width: CGFloat
    /// 상태가 바뀐 시각. `nil`이면 움직임 없이 끝난 모습이다.
    let flippedAt: Date?
    let visible: Bool
    let reduceMotion: Bool
    @Environment(\.colorScheme) private var scheme

    static let height: CGFloat = 40

    var body: some View {
        Text(flightCode)
            .font(.mono(10, .bold))
            .lineLimit(1)
            .frame(width: width, height: Self.height)
            .background(TicketTone.color(phase, scheme: scheme).opacity(0.15))
    }
}
