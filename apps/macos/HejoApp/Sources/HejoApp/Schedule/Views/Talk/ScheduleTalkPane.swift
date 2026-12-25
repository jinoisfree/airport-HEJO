import SwiftUI

/// 오른쪽 칸의 실제 대화. 관제실이나 결과를 받은 대화를 연 채로 예약 목록을 본다.
struct ScheduleTalkPane: View {
    let terminal: TerminalModel
    let talk: ScheduleTalk
    let send: ScheduleSend
    @Environment(\.palette) private var palette

    private var title: String {
        switch talk {
        case .head: "헤드에게 말로 예약"
        case .topic(_, let title): title
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { send(.closeTalk) } label: { Image(systemName: "chevron.left").frame(width: 28, height: 28) }
                    .buttonStyle(.hejo)
                    .accessibilityLabel("예약으로 돌아가기")
                    .accessibilityIdentifier("schedule.talk.close")
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 10).frame(height: 40)
            conversation.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// 고른 대화가 이 칸의 대화일 때만 채팅을 보인다. 다른 대화를 보이면 글이 엉뚱한 직원에게 간다.
    @ViewBuilder private var conversation: some View {
        if !terminal.phase.isConnected {
            ScheduleNoticePane(title: "연결이 끊겼어요", message: "다시 연결하면 대화가 보여요.") {
                SchedulePill(title: "다시 연결", id: "schedule.talk.reconnect") { terminal.reconnectArtifacts() }
            }
        } else if terminal.showsScheduleTalk(talk) {
            ChatView(model: terminal)
        } else if terminal.scheduleTalkFailed {
            ScheduleNoticePane(title: "대화를 불러오지 못했어요", message: "예약은 계속 볼 수 있어요.") {
                SchedulePill(title: "다시 불러오기", id: "schedule.talk.retry") { terminal.openScheduleTalk(talk) }
            }
        } else {
            ProgressView("대화를 불러오는 중이에요").controlSize(.small)
        }
    }
}
