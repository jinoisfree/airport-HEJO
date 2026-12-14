import SwiftUI

struct FinanceChatMessage: Identifiable {
    let id: String
    let fromUser: Bool
    let text: String
    let month: String

    init?(_ row: [String: String]) {
        guard let id = row["id"], !id.isEmpty,
              let role = row["role"], role == "user" || role == "assistant",
              let text = row["text"], !text.isEmpty, let month = row["month"] else { return nil }
        self.id = id
        self.fromUser = role == "user"
        self.text = text
        self.month = month
    }
}

struct FinanceChatView: View {
    let model: FinanceModel
    @Bindable var chat: FinanceChatModel
    let hire: AgentHireModel?
    @Environment(\.palette) private var palette
    @Local private var confirmNew = false

    private var assigned: Bool {
        !chat.profile.isEmpty && chat.agents.contains { $0["profile"] == chat.profile }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                FinanceAgentPicker(chat: chat, hire: hire)
                Spacer(minLength: 4)
                Button("새 대화", systemImage: "square.and.pencil") { confirmNew = true }
                    .disabled(!assigned || chat.busy)
                    .alert("새 대화를 시작할까요?", isPresented: $confirmNew) {
                        Button("새 대화", role: .destructive) { Task { await chat.newChat() } }
                        Button("취소", role: .cancel) {}
                    } message: {
                        Text("현재 금융 대화와 작성 중인 질문이 지워집니다.")
                    }
            }.padding(12)
            Divider()
            conversation
            Divider()
            controls.padding(12)
        }.background(palette.room)
        .onChange(of: model.month) { chat.cancelPreview() }
        .onDisappear { chat.cancelPreview() }
        .sheet(item: Binding(get: { chat.preview }, set: { if $0 == nil { chat.cancelPreview() } })) { review in
            FinanceAnalysisReview(request: review, name: chat.name, cancel: chat.cancelPreview) {
                Task { await chat.approve(id: review.id, month: model.month) }
            }
        }
    }

    private var conversation: some View {
        let messages = chat.messages.compactMap(FinanceChatMessage.init)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    FinanceMoaView(model: model)
                    ForEach(messages) { message in
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(message.fromUser ? "나" : chat.name) · \(message.month)")
                                .font(.caption.bold()).foregroundStyle(palette.dim)
                            Text(verbatim: message.text).textSelection(.enabled)
                        }
                        .padding(10)
                        .background(message.fromUser ? Color.accentColor.opacity(0.14) : palette.cardBackground,
                                    in: RoundedRectangle(cornerRadius: 12))
                        .frame(maxWidth: .infinity, alignment: message.fromUser ? .trailing : .leading)
                    }
                    if let insight = chat.insight {
                        VStack(alignment: .leading, spacing: 5) {
                            Label("기기 내 AI · 대화에 저장되지 않음", systemImage: "sparkles")
                                .font(.caption.bold()).foregroundStyle(palette.dim)
                            Text(verbatim: insight).textSelection(.enabled)
                        }
                    }
                    Color.clear.frame(height: 1).id("chat-end")
                }.padding(14)
            }
            .onChange(of: messages.last?.id, initial: true) { _, id in
                if id != nil { proxy.scrollTo("chat-end", anchor: .bottom) }
            }
            .onChange(of: chat.insight) { _, insight in
                if insight != nil { proxy.scrollTo("chat-end", anchor: .bottom) }
            }
        }
    }

    private var externalStatus: String {
        guard let caps = chat.capabilities else { return "외부 모델 확인 불가 · 로컬 집계 사용" }
        let target = [caps.provider, caps.model].filter { !$0.isEmpty }.joined(separator: " / ")
        let reason = switch caps.reason {
        case "ready": "전송 전 동의 필요"
        case "unset": "모델 미설정"
        case "unsupported": "지원하지 않는 모델"
        case "missing_key": "인증 키 없음"
        case "unassigned": "담당자 미지정"
        default: "외부 분석 사용 불가"
        }
        return target.isEmpty ? reason : "\(target) · \(reason)"
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let error = chat.error {
                Text(error).foregroundStyle(.red)
            } else if let notice = chat.notice {
                Text(notice).font(.caption)
            } else if !assigned && !chat.busy {
                Text("위에서 금융 담당자를 선택하세요.")
            }
            if assigned || chat.error != nil {
                HStack {
                    Text(externalStatus).font(.caption).foregroundStyle(palette.dim)
                    Spacer()
                    Button("새로고침", systemImage: "arrow.clockwise") { Task { await chat.refresh() } }
                        .labelStyle(.iconOnly).disabled(chat.busy)
                }
            }
            HStack {
                Label("\(model.month) · 로컬 집계", systemImage: "lock")
                Spacer()
                Toggle("기기 내 AI", isOn: $chat.onDevice).toggleStyle(.switch)
                    .disabled(chat.busy)
                    .help("이 Mac에서 다음 답변을 요약합니다. 요약은 대화에 저장하지 않습니다.")
            }.font(.caption).controlSize(.small)
            HStack {
                ForEach(["수입과 지출", "예산 잔액", "카드 실적"], id: \.self) { topic in
                    Button(topic) { chat.draft = "\(topic) 알려줘" }
                }
            }.controlSize(.small).disabled(!assigned || chat.busy || !chat.draft.isEmpty)
            FinanceChatComposer(text: $chat.draft, name: chat.name, busy: chat.sending,
                                send: { Task { await chat.send(month: model.month) } },
                                stop: { Task { await chat.stop() } })
                .disabled(!assigned || (chat.busy && !chat.sending))
            if assigned {
                HStack {
                    Button("외부 AI 전송 미리보기…") { Task { await chat.prepare(month: model.month) } }
                        .disabled(chat.busy || chat.capabilities?.ready != true ||
                                  chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Spacer()
                    Button("동의 철회") { Task { await chat.revoke() } }
                        .disabled(chat.busy && !chat.sending)
                        .help("진행 중인 답변 저장을 막습니다. 이미 보낸 자료는 회수할 수 없습니다.")
                }.controlSize(.small)
            }
        }
    }
}
