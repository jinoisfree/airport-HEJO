import SwiftUI

struct RecallChatControls: View {
    let model: TerminalModel
    let session: RecallChatSession
    @Local private var allowModel = false

    var body: some View {
        Group {
            if session.mayRegister {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Claude 앱 대화 기억 연결")
                    Text("승인한 대화 사본과 검색 색인을 서버 SSD에 보관합니다. 관제실에서 연결을 해제하면 삭제됩니다. 백업은 꺼져 있습니다.")
                    Toggle("헤드가 관련 발췌와 요청한 상세를 모델 제공자에게 전송하도록 허용", isOn: $allowModel)
                    Text("이미 전송한 내용은 해제해도 모델 세션과 답변에 남을 수 있습니다.")
                    HStack {
                        Button("저장·검색에 동의하고 연결") {
                            Task { await model.reviewRecallChat(session, register: true, allowModel: allowModel) }
                        }
                        Button("취소") { model.cancelRecallChat() }
                    }
                }.font(.callout).privacySensitive()
            } else {
                RecallChatView(phase: session.phase, cancel: model.cancelRecallChat,
                    regular: { Task { await model.useOrdinaryAttachment(session) } },
                    remember: { Task { await model.reviewRecallChat(session) } },
                    approve: { source in Task { await model.approveRecallChat(session, source: source) } })
            }
        }
        .id(ObjectIdentifier(session))
        .onChange(of: ObjectIdentifier(session)) { _, _ in allowModel = false }
        .onReceive(NotificationCenter.default.publisher(for: .recallPermissionChanged)) { _ in
            if model.recallChat === session { model.cancelRecallChat() }
        }
    }
}
