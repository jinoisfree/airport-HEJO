import HejoCore
import SwiftUI

/// 맡은 직원이 지금 하는 일을 말하는 탑승권 한 줄(높이 44). 값만 받는다.
struct VoiceTicketCard: View {
    let holders: [TicketHolder]
    /// 설정의 도구·스킬 표시가 켜져 있는가.
    let showsTools: Bool
    let displayName: (String) -> String
    let open: (DelegationLink) -> Void

    static let height: CGFloat = 44

    var body: some View {
        if let index = TicketRules.front(holders, turn: 0), let phase = holders[index].phase {
            let holder = holders[index]
            Button { open(holder.link) } label: {
                HStack(spacing: 8) {
                    Text(TicketSpeech.line(phase: phase, activity: holder.activity, showsTools: showsTools)).font(.system(size: 13))
                    TicketStub(
                        phase: phase, flightCode: holder.link.flightCode, width: 72, flippedAt: nil, visible: false, reduceMotion: true)
                }
                .frame(height: Self.height)
            }
            .buttonStyle(.hejo)
        }
    }
}
